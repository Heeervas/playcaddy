namespace PlayCaddy.Import;

/// <summary><paramref name="RelativePath"/> always uses forward slashes.</summary>
public sealed record TransferredFile(string RelativePath, long ByteSize);

public sealed class TransferReport
{
    public int SourceFiles { get; set; }
    public long SourceBytes { get; set; }
    public int Hardlinked { get; set; }
    public int Copied { get; set; }
    public int Unchanged { get; set; }

    /// <summary>Destination files newer than the source: replaced by PlayCaddy, so left alone.</summary>
    public int KeptNewer { get; set; }

    /// <summary>Files whose destination size was checked against the source after the transfer.</summary>
    public int VerifiedFiles { get; set; }
    public long VerifiedBytes { get; set; }
    public List<string> Errors { get; } = [];

    [System.Text.Json.Serialization.JsonIgnore]
    public List<TransferredFile> Files { get; } = [];
}

/// <summary>Brings a file tree into PlayCaddy's data folder by hardlink or copy. Safe to run again.</summary>
public sealed class MediaLinker
{
    // The defaults would silently skip hidden and system files.
    private static readonly EnumerationOptions AllFiles = new()
    {
        AttributesToSkip = 0,
        IgnoreInaccessible = false,
        RecurseSubdirectories = true,
    };

    private readonly TransferMode mode;
    private readonly bool dryRun;

    public MediaLinker(TransferMode mode, bool dryRun = false)
    {
        this.mode = mode;
        this.dryRun = dryRun;
    }

    public TransferReport TransferTree(string sourceRoot, string destinationRoot)
    {
        var report = new TransferReport();
        if (!Directory.Exists(sourceRoot))
        {
            return report;
        }

        foreach (string source in Directory.EnumerateFiles(sourceRoot, "*", AllFiles))
        {
            string relative = Path.GetRelativePath(sourceRoot, source);
            long size = new FileInfo(source).Length;
            report.SourceFiles++;
            report.SourceBytes += size;

            try
            {
                if (!dryRun)
                {
                    size = TransferFile(source, Path.Combine(destinationRoot, relative), report);
                }

                report.Files.Add(new TransferredFile(relative.Replace('\\', '/'), size));
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                report.Errors.Add($"{relative}: {exception.Message}");
            }
        }

        return report;
    }

    /// <summary>Returns the size of the file now at the destination.</summary>
    private long TransferFile(string source, string destination, TransferReport report)
    {
        var sourceInfo = new FileInfo(source);
        var existing = new FileInfo(destination);

        if (existing.Exists && existing.LastWriteTimeUtc > sourceInfo.LastWriteTimeUtc)
        {
            report.KeptNewer++;
            return existing.Length;
        }

        bool isUnchanged = existing.Exists
            && existing.Length == sourceInfo.Length
            && existing.LastWriteTimeUtc == sourceInfo.LastWriteTimeUtc;

        if (isUnchanged)
        {
            report.Unchanged++;
        }
        else
        {
            bool linked = false;
            AtomicFile.Replace(destination, temporary =>
            {
                linked = mode == TransferMode.Hardlink && HardLink.TryCreate(source, temporary);
                if (!linked)
                {
                    CopyFile(sourceInfo, temporary);
                }
            });
            report.Hardlinked += linked ? 1 : 0;
            report.Copied += linked ? 0 : 1;
        }

        long size = new FileInfo(destination).Length;
        if (size != sourceInfo.Length)
        {
            throw new IOException($"size mismatch after transfer: expected {sourceInfo.Length} bytes, found {size}");
        }

        report.VerifiedFiles++;
        report.VerifiedBytes += size;
        return size;
    }

    private static void CopyFile(FileInfo source, string destination)
    {
        File.Copy(source.FullName, destination);
        // Only ever applied to an independent copy: on a hardlink this would modify Playnite's file.
        File.SetAttributes(destination, FileAttributes.Normal);
        File.SetLastWriteTimeUtc(destination, source.LastWriteTimeUtc);
    }
}
