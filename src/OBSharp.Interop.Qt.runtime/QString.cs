using System.Runtime.InteropServices;

namespace OBSharp.Interop.Qt;

// QString 与托管 string 之间的隐式转换。
//
// C# 的 string 与 QString 内部都是 UTF-16，但布局不同（托管字符串由 GC 管理，
// QString 是隐式共享的 Qt 字符串），因此两边都通过原生导出逐码元复制，
// 不做任何字节层面的 reinterpret_cast。原生实现见同目录的 QStringUtf16Bridge.cpp。
partial class QString
{
    /// <summary>
    /// 托管 string 到 QString：新建一个 QString 句柄，由调用方释放。
    /// </summary>
    /// <param name="value">任意托管文本；<see langword="null"/> 得到空 QString。</param>
    /// <remarks>
    /// 逐 UTF-16 码元复制，代理对（emoji 等）原样保留；返回后托管 string 被 GC 回收不影响结果。
    /// </remarks>
    public static implicit operator QString(string value)
        => From(value);

    /// <summary>
    /// QString 到托管 string：把内容复制成新的 string，句柄本身不受影响。
    /// </summary>
    /// <param name="value">要读取的 QString 句柄；<see langword="null"/> 或无效句柄得到空串。</param>
    /// <remarks>
    /// 原生侧返回的借用缓冲区只在下一次调用前有效，因此这里立即复制。
    /// </remarks>
    public static implicit operator string(QString value)
        => ToManaged(value);

    /// <summary>
    /// 新建承载 <paramref name="value"/> 内容的 QString 句柄。
    /// </summary>
    /// <param name="value">任意托管文本；<see langword="null"/> 得到空 QString。</param>
    /// <returns>新的 QString 句柄，由调用方释放。</returns>
    public static QString From(string? value)
    {
        if (value is null)
        {
            return new QString();
        }

        // 直接给原生侧一个连续的 UTF-16 码元缓冲区：托管 string 本身就是这种布局，
        // 用 fixed 取地址即可，不需要在托管堆外再分配一份。
        unsafe
        {
            fixed (char* units = value)
            {
                return new(obsharp_char16_to_qstring(units, value.Length), ownsHandle: true);
            }
        }
    }

    /// <summary>
    /// 把 <paramref name="value"/> 的内容复制成托管 string。
    /// </summary>
    /// <param name="value">要读取的 QString 句柄；<see langword="null"/> 或无效句柄返回空串。</param>
    public static string ToManaged(QString? value)
    {
        if (value is null || value.IsInvalid)
        {
            return string.Empty;
        }

        nint units = obsharp_qstring_to_char16(value, out int length);
        if (units is 0 || length <= 0)
        {
            return string.Empty;
        }

        // 借用缓冲区只在下一次调用前有效，立刻复制成托管字符串。
        // PtrToStringUni 按 UTF-16 读取，第二个参数是码元个数（不是字节数）。
        return Marshal.PtrToStringUni(units, length);
    }

    /// <summary>
    /// 托管 UTF-16 字符串复制成新的 QString（返回原始指针，由调用方接管）。
    /// </summary>
    /// <param name="value">指向 UTF-16 码元的缓冲区。</param>
    /// <param name="length">UTF-16 码元个数。</param>
    /// <remarks>
    /// 形参用指针 + 长度而不是字符串封送：托管 string 本身就是 UTF-16 码元序列，
    /// 传指针可以让原生侧逐码元复制，且不受默认 UTF-8 字符串封送器影响。
    /// </remarks>
    [LibraryImport("obsharp-qt-shim")]
    [UnmanagedCallConv(CallConvs = [typeof(System.Runtime.CompilerServices.CallConvCdecl)])]
    private static unsafe partial nint obsharp_char16_to_qstring(char* value, int length);

    /// <summary>
    /// QString 的内容复制成 UTF-16 借用缓冲区，返回码元指针。
    /// </summary>
    /// <param name="value">要读取的 QString 句柄。</param>
    /// <param name="length">输出 UTF-16 码元个数。</param>
    [LibraryImport("obsharp-qt-shim")]
    [UnmanagedCallConv(CallConvs = [typeof(System.Runtime.CompilerServices.CallConvCdecl)])]
    private static partial nint obsharp_qstring_to_char16(QString value, out int length);
}
