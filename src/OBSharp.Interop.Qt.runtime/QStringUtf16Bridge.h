// QString 与托管 string 之间的 UTF-16 桥。
//
// 生成器只导出它自己产出的符号；这两个函数是手写补充的，源文件是
// QStringUtf16Bridge.cpp。由托管侧 QString.cs 用 LibraryImport 按同一库名调用，
// 所以这里必须带 CPP_SHIM_EXPORT：没有它函数只是普通 C++ 符号，不会进导出表，
// LibraryImport 运行时找不到入口。
//
// 码元用 char16_t（各平台固定 16 位，与 C# 的 char 一致），而不是 wchar_t
// （Linux/macOS 上为 32 位）。
#pragma once

#include <stdint.h>

#include "Generated/cpp_shim_marshal.hpp"

#if defined(__cplusplus)
extern "C" {
#endif

// QString 句柄在 shim 头文件里已前置声明为 cpp_shim_QString；
// 单独使用本头文件时也保持一致。
typedef struct cpp_shim_QString cpp_shim_QString;

/// <summary>
/// 把托管侧的 UTF-16 码元复制成一个新的 QString。
/// </summary>
/// <param name="source">UTF-16 码元缓冲区；<c>NULL</c> 时返回空 QString。</param>
/// <param name="length">UTF-16 码元个数（不是字节数）。</param>
/// <returns>新分配的 QString 句柄，所有权交给调用方，用 cpp_shim_QString_finalize 释放。</returns>
CPP_SHIM_EXPORT cpp_shim_QString* CPP_SHIM_CALL obsharp_char16_to_qstring(
    const char16_t* source,
    int32_t length);

/// <summary>
/// 把 QString 的内容复制成 UTF-16 码元缓冲区，以借用指针返回。
/// </summary>
/// <param name="source">要读取的 QString 句柄；<c>NULL</c> 时返回 <c>NULL</c> 且长度置 0。</param>
/// <param name="length">输出 UTF-16 码元个数；可为 <c>NULL</c>。</param>
/// <returns>
/// 指向 UTF-16 码元的借用指针。内容由本库按线程缓存，下一次调用本函数之前有效；
/// 托管侧必须在拷贝成 string 之前使用它，且不得释放。
/// </returns>
CPP_SHIM_EXPORT const char16_t* CPP_SHIM_CALL obsharp_qstring_to_char16(
    cpp_shim_QString* source,
    int32_t* length);

#if defined(__cplusplus)
}
#endif
