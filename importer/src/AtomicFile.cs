namespace PlayCaddy.Import;

/// <summary>
/// Copy-on-replace: new content is prepared in a sibling file and renamed over the target.
/// The old bytes are never edited, so another hardlink to them keeps its content.
/// </summary>
public static class AtomicFile
{
    public static void Replace(string destination, Action<string> writeTemporaryFile)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        string temporary = $"{destination}.{Guid.NewGuid():N}.tmp";

        try
        {
            writeTemporaryFile(temporary);
            File.Move(temporary, destination, overwrite: true);
        }
        finally
        {
            File.Delete(temporary);
        }
    }

    public static void ReplaceText(string destination, string content)
    {
        Replace(destination, temporary => File.WriteAllText(temporary, content));
    }
}
