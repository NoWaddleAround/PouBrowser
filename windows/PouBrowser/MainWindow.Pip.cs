using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.Web.WebView2.Core;
using Windows.Graphics;
using static PouBrowser.BrowserPolicy;

namespace PouBrowser;

/// <summary>
/// Picture in picture as a mini player: the tab's own WebView2 moves into a small borderless window and only its
/// video fills it, with the player's controls. The video keeps playing as it was (DRM players such as Paramount+
/// too). Pin, back-to-tab and close show when the mouse is over the window. Chromium's own picture in picture is
/// replaced, as it cannot stay out of the foreground.
/// </summary>
public sealed partial class MainWindow
{
    /// <summary>
    /// Lays the playing (else the largest) video over the whole page, which here is the whole window, with the
    /// browser's own video controls; everything else on the page turns invisible (and takes no clicks). No fullscreen:
    /// Chromium allows that only right after a click into the page. Ancestors lose what would trap a fixed element.
    /// ponytail: videos inside frames (embedded players) are not found; the main document's only.
    /// </summary>
    const string pipScript = """
        (() => {
          const size = v => v.clientWidth * v.clientHeight;
          const video = [...document.querySelectorAll('video')].sort((a, b) => (a.paused - b.paused) || (size(b) - size(a)))[0];
          if (!video || size(video) === 0) return 'none';
          const style = document.createElement('style');
          style.id = 'pou-pip';
          style.textContent = `
            html, body { overflow: hidden !important; background: #000 !important; }
            body *:not([data-pou-pip]):not([data-pou-pip-up]) { visibility: hidden !important; }
            [data-pou-pip-up] { transform: none !important; filter: none !important; backdrop-filter: none !important; perspective: none !important;
              contain: none !important; will-change: auto !important; clip-path: none !important; mask: none !important; }
            [data-pou-pip] { position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important;
              max-width: none !important; max-height: none !important; margin: 0 !important; transform: none !important;
              z-index: 2147483647 !important; object-fit: contain !important; background: #000 !important; visibility: visible !important; }`;
          document.documentElement.appendChild(style);
          video.setAttribute('data-pou-pip', video.controls ? 'controls' : '');
          for (let up = video.parentElement; up; up = up.parentElement) up.setAttribute('data-pou-pip-up', '');
          video.controls = true;
          return 'ok';
        })()
        """;

    /// <summary>Puts the page back as it was.</summary>
    const string pipUndo = """
        (() => {
          document.getElementById('pou-pip')?.remove();
          document.querySelectorAll('[data-pou-pip-up]').forEach(e => e.removeAttribute('data-pou-pip-up'));
          const video = document.querySelector('[data-pou-pip]');
          if (video) { video.controls = video.getAttribute('data-pou-pip') === 'controls'; video.removeAttribute('data-pou-pip'); }
        })()
        """;

    [DllImport("user32.dll")] static extern bool ReleaseCapture();
    [DllImport("user32.dll")] static extern nint SendMessage(nint window, int message, nint wParam, nint lParam);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out PointInt32 point);

    async void StartPip(Tab tab)
    {
        if (tab.Pip is { } open)
        {
            open.Activate();
            return;
        }
        if (tab.Core is not { } core) return;
        var window = new Window { Title = L("Bild im Bild", "Picture in picture") + " · " + core.DocumentTitle };
        window.AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "PouBrowser.ico"));
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(true, false);
        presenter.IsAlwaysOnTop = settings.PipOnTop;
        window.AppWindow.SetPresenter(presenter);

        var root = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Black), RequestedTheme = ElementTheme.Dark };
        var bar = new Grid
        {
            Height = 36, VerticalAlignment = VerticalAlignment.Top, Visibility = Visibility.Collapsed,
            Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0xB0, 0, 0, 0)),
        };
        bar.ColumnDefinitions.Add(new ColumnDefinition());
        for (var i = 0; i < 3; i++) bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        T Plain<T>(T button, string tip, int column) where T : ButtonBase
        {
            button.Padding = new Thickness(12, 6, 12, 6);
            button.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            button.BorderThickness = new Thickness(0);
            ToolTipService.SetToolTip(button, tip);
            Grid.SetColumn(button, column);
            bar.Children.Add(button);
            return button;
        }
        // The empty part of the bar moves the window, as a title bar would.
        var drag = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        var handle = WinRT.Interop.WindowNative.GetWindowHandle(window);
        drag.PointerPressed += (_, _) =>
        {
            ReleaseCapture();
            SendMessage(handle, 0xA1, 2, 0);   // WM_NCLBUTTONDOWN on HTCAPTION
        };
        bar.Children.Add(drag);
        var pin = Plain(new ToggleButton { IsChecked = settings.PipOnTop }, L("Immer im Vordergrund", "Always on top"), 1);
        void ShowPin() => pin.Content = new FontIcon { Glyph = pin.IsChecked == true ? "" : "", FontSize = 14 };
        ShowPin();
        pin.Click += (_, _) =>
        {
            settings.PipOnTop = pin.IsChecked == true;
            settings.Save();
            presenter.IsAlwaysOnTop = settings.PipOnTop;
            ShowPin();
        };
        var back = Plain(new Button { Content = new FontIcon { Glyph = "", FontSize = 14 } }, L("Zurück in den Tab", "Back to the tab"), 2);
        back.Click += (_, _) =>
        {
            window.Close();
            Tabs.SelectedItem = tab.Item;
            Activate();
        };
        var close = Plain(new Button { Content = new FontIcon { Glyph = "", FontSize = 14 } }, L("Schließen", "Close"), 3);
        close.Click += (_, _) => window.Close();

        // The bar shows while the mouse is over the window: the video itself takes every other pointer event.
        var hover = DispatcherQueue.CreateTimer();
        hover.Interval = TimeSpan.FromMilliseconds(250);
        hover.Tick += (_, _) =>
        {
            if (!GetCursorPos(out var at)) return;
            var p = window.AppWindow.Position;
            var s = window.AppWindow.Size;
            var inside = at.X >= p.X && at.X < p.X + s.Width && at.Y >= p.Y && at.Y < p.Y + s.Height;
            bar.Visibility = inside ? Visibility.Visible : Visibility.Collapsed;
        };
        hover.Start();

        // 16:9 in the bottom right corner of the screen the browser is on.
        var scale = Content.XamlRoot?.RasterizationScale ?? 1;
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        int width = (int)(480 * scale), height = (int)(270 * scale), margin = (int)(16 * scale);
        window.AppWindow.MoveAndResize(new RectInt32(area.X + area.Width - width - margin, area.Y + area.Height - height - margin, width, height));

        Host.Children.Remove(tab.View);
        tab.View.Visibility = Visibility.Visible;
        root.Children.Add(tab.View);
        root.Children.Add(bar);
        window.Content = root;
        tab.Pip = window;
        window.Closed += (_, _) =>
        {
            hover.Stop();
            EndPip(tab, root);
        };
        window.Activate();
        ShowPipNote();

        var answer = await core.ExecuteScriptAsync(pipScript);
        if (answer != "\"ok\"")
        {
            window.Close();
            Show(L("Kein Video auf dieser Seite gefunden", "No video found on this page"));
        }
    }

    void EndPip(Tab tab, Grid root)
    {
        root.Children.Remove(tab.View);
        tab.Pip = null;
        if (tabs.Contains(tab))
        {
            tab.View.Visibility = tab == current ? Visibility.Visible : Visibility.Collapsed;
            Host.Children.Add(tab.View);
            _ = tab.Core?.ExecuteScriptAsync(pipUndo);
        }
        ShowPipNote();
    }

    /// <summary>The tab in front plays in its own window: say so where the page would be.</summary>
    void ShowPipNote() => PipNote.Visibility = current?.Pip != null ? Visibility.Visible : Visibility.Collapsed;

    void PipBack_Click(object sender, RoutedEventArgs e) => current?.Pip?.Close();

    /// <summary>The video's context menu: our picture in picture in place of Chromium's.</summary>
    void VideoMenu(Tab tab, CoreWebView2Environment env, CoreWebView2ContextMenuRequestedEventArgs e)
    {
        if (e.ContextMenuTarget.Kind != CoreWebView2ContextMenuTargetKind.Video) return;
        var own = env.CreateContextMenuItem(L("Bild im Bild", "Picture in picture"), null, CoreWebView2ContextMenuItemKind.Command);
        own.CustomItemSelected += (_, _) => DispatcherQueue.TryEnqueue(() => StartPip(tab));
        var items = e.MenuItems;
        for (var i = 0; i < items.Count; i++)
        {
            if (!items[i].Name.Contains("pictureInPicture", StringComparison.OrdinalIgnoreCase)) continue;
            items.RemoveAt(i);
            items.Insert(i, own);
            return;
        }
        items.Insert(0, own);
    }
}
