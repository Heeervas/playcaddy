using Microsoft.Data.Sqlite;

namespace PlayCaddy.Import;

public static class Program
{
    private const int Success = 0;
    private const int Failure = 1;
    private const int NotReconciled = 2;

    private const string Usage = """
        Usage: playcaddy-import --source <playnite-dir> --dest <playcaddy-data-dir>
                                [--mode hardlink|copy] [--dry-run] [--snapshot-only]

          --mode           hardlink (default) shares media on the same volume; copy duplicates it
          --dry-run        print the source report without writing to the destination
          --snapshot-only  copy the 17 library databases and stop

        Exit codes: 0 success, 1 failure, 2 reconciliation found errors, so nothing was published
        """;

    public static int Main(string[] arguments)
    {
        if (arguments.Contains("--help"))
        {
            Console.WriteLine(Usage);
            return Success;
        }

        try
        {
            ReconciliationReport? report = ImportPipeline.Run(ParseArguments(arguments), Console.Error.WriteLine);
            return PrintResult(report);
        }
        catch (Exception exception) when (
            exception is ImportException or IOException or UnauthorizedAccessException or SqliteException)
        {
            Console.Error.WriteLine($"Import failed: {exception.Message}");
            return Failure;
        }
    }

    public static ImportOptions ParseArguments(IReadOnlyList<string> arguments)
    {
        string? source = null;
        string? destination = null;
        var mode = TransferMode.Hardlink;
        bool dryRun = false;
        bool snapshotOnly = false;

        for (int index = 0; index < arguments.Count; index++)
        {
            string option = arguments[index];
            switch (option)
            {
                case "--source":
                    source = ReadValue(arguments, ++index, option);
                    break;
                case "--dest":
                    destination = ReadValue(arguments, ++index, option);
                    break;
                case "--mode":
                    mode = ParseMode(ReadValue(arguments, ++index, option));
                    break;
                case "--dry-run":
                    dryRun = true;
                    break;
                case "--snapshot-only":
                    snapshotOnly = true;
                    break;
                default:
                    throw new ImportException($"Unknown option {option}.\n\n{Usage}");
            }
        }

        if (source is null || destination is null)
        {
            throw new ImportException($"--source and --dest are required.\n\n{Usage}");
        }

        if (dryRun && snapshotOnly)
        {
            throw new ImportException("--dry-run and --snapshot-only cannot be combined.");
        }

        return new ImportOptions(source, destination, mode, dryRun, snapshotOnly);
    }

    private static string ReadValue(IReadOnlyList<string> arguments, int index, string option)
    {
        if (index >= arguments.Count || arguments[index].StartsWith("--", StringComparison.Ordinal))
        {
            throw new ImportException($"{option} needs a value.");
        }

        return arguments[index];
    }

    private static TransferMode ParseMode(string value)
    {
        return value switch
        {
            "hardlink" => TransferMode.Hardlink,
            "copy" => TransferMode.Copy,
            _ => throw new ImportException($"--mode must be hardlink or copy, not {value}."),
        };
    }

    private static int PrintResult(ReconciliationReport? report)
    {
        if (report is null)
        {
            Console.WriteLine("Snapshot complete.");
            return Success;
        }

        if (report.DryRun)
        {
            Console.WriteLine(ImportPipeline.ToJson(report));
        }
        else
        {
            string outcome = report.Ok ? "Imported" : "Nothing was published. Staged";
            string reportFile = report.Ok ? ImportPipeline.ReportFile : ImportPipeline.FailedReportFile;
            Console.WriteLine(
                $"{outcome} {report.DestinationTotals!.Games} of {report.SourceTotals.Games} games with "
                + $"{report.Errors.Count} errors and {report.Warnings.Count} warnings. "
                + $"Details: {Path.Combine(report.DestinationDirectory, reportFile)}");
        }

        return report.Ok ? Success : NotReconciled;
    }
}
