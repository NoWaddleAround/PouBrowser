using System;
using System.IO;

namespace PouBrowser;

internal sealed class BrowserHttpsMode
{
    private readonly string? marker;

    private BrowserHttpsMode(string? marker, bool enabled)
    {
        this.marker = marker;
        Enabled = enabled;
    }

    internal bool Enabled { get; private set; }

    internal static BrowserHttpsMode Load(string marker)
    {
        try
        {
            File.GetAttributes(marker);
            return new BrowserHttpsMode(marker, enabled: true);
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException)
        {
            return new BrowserHttpsMode(marker, enabled: false);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return new BrowserHttpsMode(marker, enabled: true);
        }
    }

    internal BrowserHttpsMode ForPrivateWindow() => new BrowserHttpsMode(null, Enabled);

    internal void SetEnabled(bool enabled)
    {
        if (Enabled == enabled) return;
        if (marker is not null)
        {
            if (enabled)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(marker)!);
                using var settings = File.Open(marker, FileMode.OpenOrCreate, FileAccess.Write, FileShare.Read);
            }
            else
            {
                File.Delete(marker);
            }
        }
        Enabled = enabled;
    }
}
