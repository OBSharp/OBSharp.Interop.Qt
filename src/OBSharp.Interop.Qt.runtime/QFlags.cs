namespace OBSharp.Interop.Qt;

partial class QFlags
{
    public static QFlags Zero => field ??= QFlags.Create();
}