using System.Runtime.InteropServices;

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

    /// <summary>CreateHardLinkW is limited to 260 characters without the \\?\ prefix.</summary>
    private static string ToExtendedPath(string path)
    {
        string full = Path.GetFullPath(path);
        return full.StartsWith(@"\\", StringComparison.Ordinal) ? full : @"\\?\" + full;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateHardLinkW(string newFile, string existingFile, IntPtr securityAttributes);

    // Lets the test suite exercise real hardlinks when it runs on Linux.
    [DllImport("libc", EntryPoint = "link", SetLastError = true)]
    private static extern int UnixLink(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string existingFile,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string newFile);
}
