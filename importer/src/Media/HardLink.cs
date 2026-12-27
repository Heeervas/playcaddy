using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using FILETIME = System.Runtime.InteropServices.ComTypes.FILETIME;

namespace PlayCaddy.Import;

public static class HardLink
{
    // Windows: invalid function, not same device, not supported, too many links.
    private static readonly int[] WindowsFallbackErrors = [1, 17, 50, 1142];

    // Linux: EPERM, EXDEV, EMLINK, EOPNOTSUPP.
    private static readonly int[] UnixFallbackErrors = [1, 18, 31, 95];

    /// <summary>
    /// Returns false when the volume layout or file system cannot link these paths, so the caller can
    /// copy instead. Any other failure throws.
    /// </summary>
    public static bool TryCreate(string existingFile, string newFile)
    {
        bool isWindows = OperatingSystem.IsWindows();
        bool created = isWindows
            ? CreateHardLinkW(ToExtendedPath(newFile), ToExtendedPath(existingFile), IntPtr.Zero)
            : UnixLink(existingFile, newFile) == 0;
        if (created)
        {
            return true;
        }

        int error = Marshal.GetLastPInvokeError();
        if ((isWindows ? WindowsFallbackErrors : UnixFallbackErrors).Contains(error))
        {
            return false;
        }

        throw new IOException(
            $"Could not hardlink {existingFile}: {Marshal.GetPInvokeErrorMessage(error)} (error {error})");
    }

    /// <summary>
    /// True when both paths name the same bytes on disk. Platforms without an identity check also
    /// return true: callers then make a needless copy instead of trusting a link.
    /// </summary>
    public static bool AreSamePhysicalFile(string pathA, string pathB)
    {
        if (OperatingSystem.IsWindows())
        {
            return ReadWindowsIdentity(pathA) == ReadWindowsIdentity(pathB);
        }

        return !OperatingSystem.IsLinux() || ReadLinuxIdentity(pathA) == ReadLinuxIdentity(pathB);
    }

    /// <summary>Win32 calls are limited to 260 characters without the \\?\ prefix.</summary>
    internal static string ToExtendedPath(string path)
    {
        string full = Path.GetFullPath(path);
        return full.StartsWith(@"\\", StringComparison.Ordinal) ? full : @"\\?\" + full;
    }

    private static (ulong Volume, ulong File) ReadWindowsIdentity(string path)
    {
        using SafeFileHandle handle = File.OpenHandle(
            path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (!GetFileInformationByHandle(handle, out FileInformation information))
        {
            throw IdentityFailed(path);
        }

        ulong file = ((ulong)information.FileIndexHigh << 32) | information.FileIndexLow;
        return (information.VolumeSerialNumber, file);
    }

    /// <summary>statx has the same layout on every architecture: inode at byte 32, device at byte 136.</summary>
    private static (ulong Volume, ulong File) ReadLinuxIdentity(string path)
    {
        const int CurrentDirectory = -100;
        const uint InodeMask = 0x100;
        var buffer = new byte[256];
        if (LinuxStatx(CurrentDirectory, path, 0, InodeMask, buffer) != 0)
        {
            throw IdentityFailed(path);
        }

        return (BitConverter.ToUInt64(buffer, 136), BitConverter.ToUInt64(buffer, 32));
    }

    private static IOException IdentityFailed(string path)
    {
        int error = Marshal.GetLastPInvokeError();
        return new IOException($"Could not identify {path}: {Marshal.GetPInvokeErrorMessage(error)} (error {error})");
    }

    /// <summary>BY_HANDLE_FILE_INFORMATION.</summary>
    [StructLayout(LayoutKind.Sequential)]
    private struct FileInformation
    {
        public uint Attributes;
        public FILETIME CreationTime;
        public FILETIME LastAccessTime;
        public FILETIME LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file, out FileInformation information);

    [DllImport("libc", EntryPoint = "statx", SetLastError = true)]
    private static extern int LinuxStatx(
        int directory,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string path,
        int flags,
        uint mask,
        [Out] byte[] buffer);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateHardLinkW(string newFile, string existingFile, IntPtr securityAttributes);

    // Lets the test suite exercise real hardlinks when it runs on Linux.
    [DllImport("libc", EntryPoint = "link", SetLastError = true)]
    private static extern int UnixLink(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string existingFile,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string newFile);
}
