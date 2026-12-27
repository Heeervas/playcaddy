using System.Security.Cryptography;
using System.Text.Json.Serialization;

namespace PlayCaddy.Import;

/// <summary><paramref name="RelativePath"/> always uses forward slashes.</summary>
public sealed record TransferredFile(string RelativePath, long ByteSize);

public sealed record StagedFile(string StagedPath, string PublishedPath);

public sealed record PublishedBackup(string PublishedPath, string? BackupPath);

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

    [JsonIgnore]
    public List<TransferredFile> Files { get; } = [];

    /// <summary>New or changed files that <see cref="MediaLinker.Publish"/> still has to move into place.</summary>
    [JsonIgnore]
    public List<StagedFile> Staged { get; } = [];
}

/// <summary>
/// Brings a file tree into a staging folder by hardlink or copy, leaving published files alone until
/// <see cref="Publish"/>. Safe to run again.
/// </summary>
public sealed class MediaLinker
{
    private readonly TransferMode mode;
    private readonly bool dryRun;

    public MediaLinker(TransferMode mode, bool dryRun = false)
    {
        this.mode = mode;
        this.dryRun = dryRun;
    }

    /// <summary>
    /// Stages the files that are new or differ from the published ones. With <paramref name="stageAll"/>
    /// the staging folder gets every source file, so that it can be read as a complete snapshot.
    /// </summary>
    public TransferReport TransferTree(
        string sourceRoot,
        string publishedRoot,
        string stagedRoot,
        bool stageAll = false)
    {
        var report = new TransferReport();
        // Checked first: a link to a missing folder would look like a folder that does not exist.
        SafePath.RejectLink(sourceRoot);
        if (!Directory.Exists(sourceRoot))
        {
            return report;
        }

        foreach (string source in SafePath.EnumerateFiles(sourceRoot))
        {
            string relative = Path.GetRelativePath(sourceRoot, source);
            long size = new FileInfo(source).Length;
            report.SourceFiles++;
            report.SourceBytes += size;

            try
            {
                if (!dryRun)
                {
                    var paths = new StagedFile(Path.Combine(stagedRoot, relative), Path.Combine(publishedRoot, relative));
                    size = TransferFile(source, paths, stageAll, report);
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

    /// <summary>
    /// Moves staged files into place, saving backups of overwritten files in <paramref name="backupRoot"/>
    /// so <see cref="Rollback"/> can restore the prior generation if any subsequent step fails.
    /// </summary>
    public static void Publish(TransferReport report, string backupRoot, List<PublishedBackup> journal)
    {
        foreach (StagedFile file in report.Staged)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file.PublishedPath)!);
            string? backupPath = null;
            if (File.Exists(file.PublishedPath))
            {
                Directory.CreateDirectory(backupRoot);
                backupPath = Path.Combine(backupRoot, $"{journal.Count}.bak");
                File.Move(file.PublishedPath, backupPath, overwrite: true);
            }

            try
            {
                File.Move(file.StagedPath, file.PublishedPath, overwrite: true);
                journal.Add(new PublishedBackup(file.PublishedPath, backupPath));
            }
            catch
            {
                if (backupPath is not null && File.Exists(backupPath) && !File.Exists(file.PublishedPath))
                {
                    File.Move(backupPath, file.PublishedPath, overwrite: true);
                }

                throw;
            }
        }
    }

    /// <summary>
    /// Restores files moved by <see cref="Publish"/> in reverse order. Never silently drops errors:
    /// returns one diagnostic per file that could not be restored, leaving its backup intact.
    /// </summary>
    public static List<string> Rollback(List<PublishedBackup> journal)
    {
        List<string> errors = [];
        for (int index = journal.Count - 1; index >= 0; index--)
        {
            PublishedBackup entry = journal[index];
            try
            {
                if (entry.BackupPath is not null)
                {
                    if (!File.Exists(entry.BackupPath))
                    {
                        errors.Add($"{entry.PublishedPath}: expected backup '{entry.BackupPath}' is missing");
                        continue;
                    }

                    File.Move(entry.BackupPath, entry.PublishedPath, overwrite: true);
                }
                else if (File.Exists(entry.PublishedPath))
                {
                    File.Delete(entry.PublishedPath);
                }
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                errors.Add($"{entry.PublishedPath}: {exception.Message}");
            }
        }

        return errors;
    }

    /// <summary>Returns the size of the file that will be at the destination once published.</summary>
    private long TransferFile(string source, StagedFile paths, bool stageAll, TransferReport report)
    {
        var sourceInfo = new FileInfo(source);
        var existing = new FileInfo(paths.PublishedPath);

        bool isNewer = existing.Exists && existing.LastWriteTimeUtc > sourceInfo.LastWriteTimeUtc;
        bool sameInode = existing.Exists && HardLink.AreSamePhysicalFile(source, paths.PublishedPath);
        // Never trust size+mtime alone: verify same physical inode (hardlink mode) or exact SHA-256 content.
        // In copy mode, an existing hardlink must always be detached into an independent copy.
        bool isUnchanged = false;
        if (existing.Exists && !isNewer && existing.Length == sourceInfo.Length)
        {
            if (sameInode)
            {
                isUnchanged = mode == TransferMode.Hardlink;
            }
            else
            {
                isUnchanged = HashFile(source).SequenceEqual(HashFile(paths.PublishedPath));
            }
        }

        bool linked = false;
        if (stageAll || !(isNewer || isUnchanged))
        {
            linked = LinkOrCopy(sourceInfo, paths.StagedPath);
        }

        if (isNewer)
        {
            report.KeptNewer++;
            return existing.Length;
        }

        if (isUnchanged)
        {
            report.Unchanged++;
        }
        else
        {
            report.Staged.Add(paths);
            report.Hardlinked += linked ? 1 : 0;
            report.Copied += linked ? 0 : 1;
        }

        long size = new FileInfo(isUnchanged ? paths.PublishedPath : paths.StagedPath).Length;
        if (size != sourceInfo.Length)
        {
            throw new IOException($"size mismatch after transfer: expected {sourceInfo.Length} bytes, found {size}");
        }

        report.VerifiedFiles++;
        report.VerifiedBytes += size;
        return size;
    }

    /// <summary>Returns true when the file was hardlinked.</summary>
    private bool LinkOrCopy(FileInfo source, string destination)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        // Windows cannot delete a read-only link, and clearing the flag would change Playnite's file.
        bool canLink = mode == TransferMode.Hardlink && !source.IsReadOnly;
        if (canLink && HardLink.TryCreate(source.FullName, destination))
        {
            return true;
        }

        CopyFile(source, destination);
        return false;
    }

    private static void CopyFile(FileInfo source, string destination)
    {
        File.Copy(source.FullName, destination);
        // Only ever applied to an independent copy: on a hardlink this would modify Playnite's file.
        File.SetAttributes(destination, FileAttributes.Normal);
        File.SetLastWriteTimeUtc(destination, source.LastWriteTimeUtc);

        if (!HashFile(source.FullName).SequenceEqual(HashFile(destination)))
        {
            throw new IOException("content mismatch after copy");
        }
    }

    private static byte[] HashFile(string path)
    {
        using FileStream stream = File.OpenRead(path);
        return SHA256.HashData(stream);
    }
}
