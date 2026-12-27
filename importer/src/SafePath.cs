using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace PlayCaddy.Import;

/// <summary>Keeps links and junctions from redirecting a read or a write into another folder.</summary>
public static class SafePath
{
    private const uint ShareAll = 7;
    private const uint OpenExisting = 3;
    private const uint BackupSemantics = 0x02000000; // Required to open a directory.
    private const uint VolumeNameNt = 2; // Works for volumes without a drive letter and for network shares.

    // The defaults would silently skip hidden and system files.
    private static readonly EnumerationOptions AllEntries = new()
    {
        AttributesToSkip = 0,
        IgnoreInaccessible = false,
    };

    /// <summary>Compares physical locations, so an alias of a folder counts as that folder. Neither has to exist.</summary>
    public static bool Overlap(string first, string second)
    {
        string physicalFirst = Resolve(first);
        string physicalSecond = Resolve(second);
        return Contains(physicalFirst, physicalSecond) || Contains(physicalSecond, physicalFirst);
    }

    /// <summary>Lists all files below a folder and throws at the first link instead of following it.</summary>
    public static IEnumerable<string> EnumerateFiles(string root)
    {
        RejectLink(root);
        var folders = new Stack<string>();
        folders.Push(root);

        while (folders.TryPop(out string? folder))
        {
            foreach (FileSystemInfo entry in new DirectoryInfo(folder).EnumerateFileSystemInfos("*", AllEntries))
            {
                RejectLink(entry.FullName, entry.Attributes);
                if (entry is DirectoryInfo)
                {
                    folders.Push(entry.FullName);
                }
                else
                {
                    yield return entry.FullName;
                }
            }
        }
    }

    /// <summary>Checks a file, or a folder and everything below it. A missing path is fine.</summary>
    public static void RejectLinks(string path)
    {
        RejectLink(path);
        if (Directory.Exists(path))
        {
            // Counting walks the whole tree, which is what performs the check.
            _ = EnumerateFiles(path).Count();
        }
    }

    public static void RejectLink(string path)
    {
        try
        {
            RejectLink(path, File.GetAttributes(path));
        }
        catch (Exception exception) when (exception is FileNotFoundException or DirectoryNotFoundException)
        {
            // Nothing there, so nothing to follow.
        }
    }

    private static void RejectLink(string path, FileAttributes attributes)
    {
        if (attributes.HasFlag(FileAttributes.ReparsePoint))
        {
            throw new ImportException(
                $"{path} is a link or junction. The import only works on real files and folders.");
        }
    }

    private static bool Contains(string parent, string child)
    {
        char separator = Path.DirectorySeparatorChar;
        StringComparison comparison =
            OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        return (child.TrimEnd(separator) + separator).StartsWith(parent.TrimEnd(separator) + separator, comparison);
    }

    /// <summary>Resolves the part of the path that exists and appends the rest. Use the result to compare only.</summary>
    private static string Resolve(string path)
    {
        string full = Path.GetFullPath(path);
        string existing = full;
        while (!Directory.Exists(existing) && Path.GetDirectoryName(existing) is { } parent)
        {
            existing = parent;
        }

        string physical = OperatingSystem.IsWindows() ? ReadWindowsPath(existing) : ReadUnixPath(existing);
        return Path.Combine(physical, full[existing.Length..].TrimStart(Path.DirectorySeparatorChar));
    }

    private static string ReadWindowsPath(string folder)
    {
        using SafeFileHandle handle = CreateFileW(
            HardLink.ToExtendedPath(folder), 0, ShareAll, IntPtr.Zero, OpenExisting, BackupSemantics, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            throw ResolveFailed(folder);
        }

        var buffer = new char[32768];
        uint length = GetFinalPathNameByHandleW(handle, buffer, (uint)buffer.Length, VolumeNameNt);
        if (length == 0 || length >= buffer.Length)
        {
            throw ResolveFailed(folder);
        }

        return new string(buffer, 0, (int)length);
    }

    private static string ReadUnixPath(string folder)
    {
        IntPtr resolved = UnixRealPath(folder, IntPtr.Zero);
        if (resolved == IntPtr.Zero)
        {
            throw ResolveFailed(folder);
        }

        try
        {
            return Marshal.PtrToStringUTF8(resolved)!;
        }
        finally
        {
            UnixFree(resolved);
        }
    }

    private static IOException ResolveFailed(string folder)
    {
        int error = Marshal.GetLastPInvokeError();
        return new IOException(
            $"Could not resolve {folder}: {Marshal.GetPInvokeErrorMessage(error)} (error {error})");
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string path,
        uint access,
        uint share,
        IntPtr securityAttributes,
        uint disposition,
        uint flags,
        IntPtr template);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern uint GetFinalPathNameByHandleW(
        SafeFileHandle file,
        [Out] char[] path,
        uint pathLength,
        uint flags);

    [DllImport("libc", EntryPoint = "realpath", SetLastError = true)]
    private static extern IntPtr UnixRealPath([MarshalAs(UnmanagedType.LPUTF8Str)] string path, IntPtr buffer);

    [DllImport("libc", EntryPoint = "free")]
    private static extern void UnixFree(IntPtr pointer);
}
