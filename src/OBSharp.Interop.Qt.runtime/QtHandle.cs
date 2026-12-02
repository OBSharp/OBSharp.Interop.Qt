using System.Runtime.InteropServices;

namespace OBSharp.Interop.Qt;

/// <summary>
/// Represents a handle to a Qt object.
/// </summary>
/// <param name="invalidHandleValue">The value representing an invalid handle.</param>
/// <param name="ownsHandle">Indicates whether the handle is owned and should be released.</param>
public closed class QtHandle(nint invalidHandleValue, bool ownsHandle) : SafeHandle(invalidHandleValue, ownsHandle)
{
    /// <summary>
    /// Converts the current handle to a specified QtHandle type.
    /// </summary>
    /// <typeparam name="T">The type of QtHandle to convert to.</typeparam>
    /// <returns>An instance of the specified QtHandle type representing the same handle.</returns>
    public T As<T>() where T : QtHandle, new()
    {
        T t = new();
        t.SetHandle(handle);
        return t;
    }
}