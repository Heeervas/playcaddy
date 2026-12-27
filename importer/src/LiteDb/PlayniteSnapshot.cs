using System.Security.Cryptography;

namespace PlayCaddy.Import;

public sealed record SnapshotFile(string Name, long Bytes, string Sha256);

/// <summary>Copies the library databases so that LiteDB never opens a file inside Playnite's folder.</summary>
public static class PlayniteSnapshot
{
    public static IReadOnlyList<SnapshotFile> Create(string libraryDirectory, string snapshotDirectory)
    {
        SafePath.RejectLink(libraryDirectory);
        SafePath.RejectLinks(snapshotDirectory);
        Directory.CreateDirectory(snapshotDirectory);
        var copied = new List<(FileInfo Before, string Target)>();

        foreach (string name in PlayniteDatabases.All)
        {
            var source = new FileInfo(Path.Combine(libraryDirectory, name + ".db"));
            string target = Path.Combine(snapshotDirectory, name + ".db");
            SafePath.RejectLink(source.FullName);

            if (!source.Exists)
            {
                // A copy left by an earlier run must not stand in for a database that is gone.
                File.Delete(target);
                continue;
            }

            CopyDatabase(source.FullName, target);
            copied.Add((source, target));
        }

        foreach ((FileInfo before, _) in copied)
        {
            var after = new FileInfo(before.FullName);
            if (after.Length != before.Length || after.LastWriteTimeUtc != before.LastWriteTimeUtc)
            {
                throw new ImportException(
                    $"{before.Name} changed while the snapshot was taken. Close Playnite and run the import again.");
            }
        }

        return copied.Select(file => Describe(file.Target)).ToList();
    }

    private static void CopyDatabase(string source, string target)
    {
        try
        {
            AtomicFile.Replace(target, temporary =>
            {
                // FileShare.Read refuses a database that something else has open for writing.
                using var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read);
                using var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write);
                input.CopyTo(output);
            });
        }
        catch (IOException exception)
        {
            throw new ImportException(
                $"Could not copy {source}: {exception.Message} If Playnite is running, close it and try again.",
                exception);
        }
    }

    private static SnapshotFile Describe(string path)
    {
        using FileStream stream = File.OpenRead(path);
        string hash = Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
        return new SnapshotFile(Path.GetFileName(path), stream.Length, hash);
    }
}
