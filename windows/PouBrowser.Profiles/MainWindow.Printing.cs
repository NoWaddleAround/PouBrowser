using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Microsoft.Windows.Storage.Pickers;
using Windows.Storage;
using Windows.Storage.Streams;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private bool exportingPdf;
    private long printContextVersion;
    private bool CanPrintPage => !exportingPdf && !closingForHistory &&
        SelectedTab is { Closed: false, IsPopup: false, Core: not null, ConnectionDocument.CertificateIssue: null };

    private void PrintPageClicked(object sender, RoutedEventArgs args) => PrintPage();

    private void PrintPage()
    {
        if (!CanPrintPage || SelectedTab is not { Core: { } core } tab) return;
        try
        {
            core.ShowPrintUI(CoreWebView2PrintDialogKind.Browser);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException)
        {
            tab.ShowStatus("Could not open the print preview.");
        }
    }

    private async void SavePageAsPdf(object sender, RoutedEventArgs args)
    {
        if (!CanPrintPage || SelectedTab is not { Core: { } core, ConnectionDocument: { } document } tab) return;

        exportingPdf = true;
        try
        {
            RefreshButtons();
            var source = core.Source;
            var version = printContextVersion;
            bool IsCurrent() => !closingForHistory && SelectedTab == tab && !tab.Closed && tab.Core == core &&
                printContextVersion == version && ReferenceEquals(tab.ConnectionDocument, document) && core.Source == source;

            var picker = new FileSavePicker(AppWindow.Id)
            {
                Title = "Save page as PDF",
                SuggestedFileName = "PouBrowser-Page",
                DefaultFileExtension = ".pdf",
                ShowOverwritePrompt = true,
            };
            picker.FileTypeChoices.Add("PDF document", new[] { ".pdf" });
            var file = await picker.PickSaveFileAsync();
            if (file is null) return;
            if (!IsCurrent())
            {
                SelectedTab?.ShowStatus("The page changed. No PDF was saved.");
                return;
            }

            var destination = file.Path;
            if (!Path.IsPathFullyQualified(destination) ||
                !Path.GetExtension(destination).Equals(".pdf", StringComparison.OrdinalIgnoreCase))
                throw new ArgumentException("Only a local PDF destination is supported.");

            var original = new FileInfo(destination);
            var replace = original.Exists;
            using var rendered = await core.PrintToPdfStreamAsync(null);
            if (rendered is null || rendered.Size == 0) throw new IOException("WebView2 did not produce a PDF.");
            if (!IsCurrent())
            {
                SelectedTab?.ShowStatus("The page changed. No PDF was saved.");
                return;
            }

            var staged = Path.Combine(Path.GetDirectoryName(destination)!, Guid.NewGuid().ToString("N") + ".pdf");
            using (File.Open(staged, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {}
            var ownsStaged = true;
            try
            {
                var stagedFile = await StorageFile.GetFileFromPathAsync(staged);
                using (var output = await stagedFile.OpenAsync(FileAccessMode.ReadWrite))
                using (var reader = rendered.GetInputStreamAt(0))
                using (var writer = output.GetOutputStreamAt(0))
                {
                    if (await RandomAccessStream.CopyAsync(reader, writer) != rendered.Size || !await writer.FlushAsync())
                        throw new IOException("Could not write the complete PDF.");
                }
                if (!IsCurrent())
                {
                    SelectedTab?.ShowStatus("The page changed. No PDF was saved.");
                    return;
                }

                var current = new FileInfo(destination);
                if (replace && (!current.Exists || current.LastWriteTimeUtc != original.LastWriteTimeUtc ||
                    current.Length != original.Length))
                {
                    tab.ShowStatus("The destination changed. No PDF was saved.");
                    return;
                }
                File.Move(staged, destination, overwrite: replace);
                ownsStaged = false;
                tab.ShowStatus("Page saved as PDF.", InfoBarSeverity.Informational);
            }
            finally
            {
                if (ownsStaged) File.Delete(staged);
            }
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException or
            ArgumentException or IOException or UnauthorizedAccessException)
        {
            if (!tab.Closed) tab.ShowStatus("Could not save this page as a PDF.");
        }
        finally
        {
            exportingPdf = false;
            if (Tabs.XamlRoot is not null) RefreshButtons();
        }
    }
}
