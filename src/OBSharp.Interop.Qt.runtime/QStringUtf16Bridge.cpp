// QString 与托管 string 之间的 UTF-16 桥（原生实现）。
//
// C# 的 string 与 QString 内部都是 UTF-16，但布局不同（托管字符串由 GC 管理，
// QString 是隐式共享的 Qt 字符串），必须逐码元复制，不能 reinterpret_cast。
// 这里导出两个 C 函数，由同目录的 QString.cs 通过 LibraryImport 调用：
//
//   obsharp_char16_to_qstring   托管 UTF-16 -> 新的 QString（所有权交给调用方）
//   obsharp_qstring_to_char16   QString -> 借用 UTF-16 缓冲区（托管侧复制后即失效）
//
// 码元类型用 char16_t 而不是 wchar_t：char16_t 各平台固定 16 位，与 C# 的 char、
// QString 内部码元一一对应，两边都不需要按平台宽度做转换。
//
// 生成器的 PCH 里只有 qchar.h（没有任何 QString 头），因此本文件自己 include
// QString；PCH 是否启用都能编译。

#include "Generated/cpp_shim_marshal.hpp"
#include "Generated/obsharp-qt-shim.h"
#include "QStringUtf16Bridge.h"

#include <QtCore/QChar>
#include <QtCore/QString>
#include <QtCore/qstring.h>

namespace
{
    // QString -> 托管 string 的借用缓冲区，按线程缓存：下一次调用前有效。
    // 用 char16_t 存储，返回值可以直接以它交回托管侧。
    struct BorrowedCodeUnits
    {
        std::vector<char16_t> Units;
    };

    thread_local BorrowedCodeUnits Borrowed;
}

extern "C"
{
    /// <summary>
    /// 把托管侧的 UTF-16 码元复制成一个新的 QString。
    /// </summary>
    /// <param name="source">UTF-16 码元缓冲区；<c>nullptr</c> 时返回空 QString。</param>
    /// <param name="length">UTF-16 码元个数（不是字节数）。</param>
    /// <returns>新分配的 QString 指针，所有权交给调用方。</returns>
    CPP_SHIM_EXPORT cpp_shim_QString* CPP_SHIM_CALL obsharp_char16_to_qstring(
        const char16_t* source,
        int32_t length)
    {
        // QString 的默认构造是 Qt 6 公开入口，得到 null QString（空串）。
        QString* result = new QString();

        if (source == nullptr || length <= 0)
        {
            return reinterpret_cast<cpp_shim_QString*>(result);
        }

        // 先 reserve 再逐码元 append，避免大字符串反复扩容。
        result->reserve(static_cast<int>(length));

        for (int32_t index = 0; index < length; ++index)
        {
            // char16_t 就是 QString 内部使用的码元宽度，直接交给 QChar 即可；
            // 代理对（emoji 等）按字面保留，QString 自身负责解释。
            result->append(QChar(source[index]));
        }

        return reinterpret_cast<cpp_shim_QString*>(result);
    }

    /// <summary>
    /// 把 QString 的内容复制成 UTF-16 码元缓冲区，以借用指针返回。
    /// </summary>
    /// <param name="source">要读取的 QString 指针；<c>nullptr</c> 时返回 <c>nullptr</c> 且长度置 0。</param>
    /// <param name="length">输出 UTF-16 码元个数；可为 <c>nullptr</c>。</param>
    /// <returns>
    /// 指向 UTF-16 码元的借用指针。内容由本库按线程缓存，下一次调用本函数之前有效；
    /// 托管侧必须在拷贝成 string 之前使用它，且不得释放。
    /// </returns>
    CPP_SHIM_EXPORT const char16_t* CPP_SHIM_CALL obsharp_qstring_to_char16(
        cpp_shim_QString* source,
        int32_t* length)
    {
        if (length != nullptr)
        {
            *length = 0;
        }

        const QString* text = reinterpret_cast<const QString*>(source);
        if (text == nullptr || text->isEmpty())
        {
            return nullptr;
        }

        const qsizetype unitCount = text->size();
        Borrowed.Units.resize(static_cast<size_t>(unitCount));
        for (qsizetype index = 0; index < unitCount; ++index)
        {
            Borrowed.Units[static_cast<size_t>(index)] =
                static_cast<char16_t>(text->at(index).unicode());
        }

        if (length != nullptr)
        {
            *length = static_cast<int32_t>(unitCount);
        }

        return Borrowed.Units.data();
    }
}
