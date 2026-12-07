using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Web.WebView2.Core;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace PouBrowser;

public sealed partial class MainWindow
{
    const string PreviewChannel = "riftatlas-preview\n";
    const string ApiChannel = "riftatlas-api\n";
    static readonly HttpClient riftAtlasHttp = new() { Timeout = TimeSpan.FromSeconds(6) };
    static readonly Regex gamePathRegex = new(@"(?:^|/)game(?:/|$)", RegexOptions.Compiled);
    long lastRiftAtlasPreview;
    bool capturingRiftAtlasPreview;

    sealed record PreviewRequest(Guid nonce, double[]? rect, double[][]? rects);
    sealed record ApiRequest(Guid nonce, string path, JsonElement data);

    static bool IsAllowedRiftAtlasPage(Uri from) =>
        (from.Scheme == "https" && from.Host == "play.riftatlas.com" && from.Port == 443 && gamePathRegex.IsMatch(from.AbsolutePath))
        || (from.Scheme == "http" && from.Host == "127.0.0.1" && from.Port == 8765 && from.AbsolutePath == "/riftatlas-fixture");

    bool RiftAtlasPreview(Tab tab, CoreWebView2 core, CoreWebView2WebMessageReceivedEventArgs message)
    {
        if (tab.Private || !Uri.TryCreate(message.Source, UriKind.Absolute, out var from)
            || !IsAllowedRiftAtlasPage(from) || message.Source != core.Source) return false;
        string value;
        try { value = message.TryGetWebMessageAsString(); }
        catch (ArgumentException) { return false; }

        if (value.StartsWith(ApiChannel, StringComparison.Ordinal))
        {
            if (value.Length <= 760_000 && extensions.Any(extension => extension.IsEnabled && extension.Name == "RiftAtlas lokal"))
            {
                try
                {
                    var req = JsonSerializer.Deserialize<ApiRequest>(value[ApiChannel.Length..]);
                    if (req != null && req.nonce != Guid.Empty && req.path is "catalog" or "vision" or "state")
                        ProxyRiftAtlasApi(tab, core, message.Source, req);
                }
                catch (JsonException) { }
            }
            return true;
        }

        if (!value.StartsWith(PreviewChannel, StringComparison.Ordinal)) return false;
        if (value.Length <= 4096 && extensions.Any(extension => extension.IsEnabled && extension.Name == "RiftAtlas lokal"))
        {
            try
            {
                var request = JsonSerializer.Deserialize<PreviewRequest>(value[PreviewChannel.Length..]);
                if (request == null || request.nonce == Guid.Empty) return true;
                if (tab != current || capturingRiftAtlasPreview || Environment.TickCount64 - lastRiftAtlasPreview < 150)
                {
                    core.PostWebMessageAsJson(JsonSerializer.Serialize(new
                    {
                        channel = "riftatlas-preview", request = request.nonce, busy = true,
                    }));
                    return true;
                }
                var list = request.rects ?? (request.rect != null ? [request.rect] : []);
                var valid = list.Take(10).Where(r => r is [var x, var y, var right, var bottom]
                    && x >= 0 && y >= 0 && right <= 1 && bottom <= 1
                    && right > x && bottom > y && (right - x) * (bottom - y) <= .35).ToArray();
                if (valid.Length > 0)
                    CaptureRiftAtlas(tab, core, message.Source, request.nonce, valid);
            }
            catch (JsonException) { }
        }
        return true;
    }

    async void ProxyRiftAtlasApi(Tab tab, CoreWebView2 core, string source, ApiRequest req)
    {
        var generation = tab.PageGeneration;
        string payload;
        try
        {
            using var httpReq = new HttpRequestMessage(
                req.path == "catalog" ? HttpMethod.Get : HttpMethod.Post,
                $"http://127.0.0.1:8765/api/riftatlas/{req.path}");
            httpReq.Headers.Add("X-RiftAtlas-Bridge", "1");
            if (req.path != "catalog")
                httpReq.Content = new StringContent(req.data.GetRawText(), Encoding.UTF8, "application/json");
            using var response = await riftAtlasHttp.SendAsync(httpReq);
            var body = await response.Content.ReadAsStringAsync();
            payload = response.IsSuccessStatusCode
                ? JsonSerializer.Serialize(new { channel = "riftatlas-api", request = req.nonce, body })
                : JsonSerializer.Serialize(new { channel = "riftatlas-api", request = req.nonce, body });
        }
        catch (Exception ex)
        {
            payload = JsonSerializer.Serialize(new { channel = "riftatlas-api", request = req.nonce, error = ex.Message });
        }
        if (tab.Core == core && tab.PageGeneration == generation && core.Source == source)
        {
            try { core.PostWebMessageAsJson(payload); }
            catch (Exception error) when (error is COMException or InvalidOperationException) { }
        }
    }

    async void CaptureRiftAtlas(Tab tab, CoreWebView2 core, string source, Guid nonce, double[][] rects)
    {
        capturingRiftAtlasPreview = true;
        lastRiftAtlasPreview = Environment.TickCount64;
        var generation = tab.PageGeneration;
        try
        {
            using var capture = new InMemoryRandomAccessStream();
            await core.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, capture);
            capture.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(capture);
            var pngs = new string?[rects.Length];
            for (var i = 0; i < rects.Length; i++)
            {
                var r = rects[i];
                var bounds = new BitmapBounds
                {
                    X = (uint)(r[0] * decoder.PixelWidth),
                    Y = (uint)(r[1] * decoder.PixelHeight),
                };
                bounds.Width = (uint)(r[2] * decoder.PixelWidth) - bounds.X;
                bounds.Height = (uint)(r[3] * decoder.PixelHeight) - bounds.Y;
                if (bounds.Width < 18 || bounds.Height < 18) continue;
                using var pixels = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
                    new BitmapTransform { Bounds = bounds }, ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.DoNotColorManage);
                using var output = new InMemoryRandomAccessStream();
                var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, output);
                encoder.SetSoftwareBitmap(pixels);
                var scale = Math.Min(1, 256d / Math.Max(bounds.Width, bounds.Height));
                encoder.BitmapTransform.ScaledWidth = (uint)Math.Max(1, Math.Round(bounds.Width * scale));
                encoder.BitmapTransform.ScaledHeight = (uint)Math.Max(1, Math.Round(bounds.Height * scale));
                await encoder.FlushAsync();
                using var reader = new DataReader(output.GetInputStreamAt(0));
                var bytes = new byte[await reader.LoadAsync((uint)output.Size)];
                reader.ReadBytes(bytes);
                if (bytes.Length <= 512 * 1024) pngs[i] = Convert.ToBase64String(bytes);
            }
            if (tab == current && tab.Core == core && tab.PageGeneration == generation && core.Source == source)
                core.PostWebMessageAsJson(JsonSerializer.Serialize(new
                {
                    channel = "riftatlas-preview", request = nonce, png = pngs.FirstOrDefault(), pngs,
                }));
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException) { }
        finally { capturingRiftAtlasPreview = false; }
    }
}
