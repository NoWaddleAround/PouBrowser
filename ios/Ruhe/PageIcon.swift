import ImageIO
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum PageIcon {
    @MainActor static func load(from webView: WKWebView) async -> BrowserImage? {
        // The icon uses the page's network and cookie store. A third-party icon or redirect is skipped.
        let script = """
            const element = document.querySelector('link[rel~="icon"][href]');
            const target = element ? new URL(element.getAttribute('href'), document.baseURI)
                                   : new URL('/favicon.ico', location.origin);
            if (target.origin !== location.origin || !/^https?:$/.test(target.protocol)) return null;
            const response = await fetch(target, {
                credentials: 'same-origin', redirect: 'error', referrerPolicy: 'no-referrer',
                signal: AbortSignal.timeout(4000)
            });
            if (!response.ok || !response.body) return null;
            const reader = response.body.getReader();
            let size = 0, bytes = '';
            for (;;) {
                const {done, value} = await reader.read();
                if (done) return btoa(bytes);
                size += value.length;
                if (size > 98304) { await reader.cancel(); return null; }
                for (const byte of value) bytes += String.fromCharCode(byte);
            }
            """
        guard let encoded = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String,
              encoded.utf8.count <= 131_072,
              let data = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width <= 4096,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height <= 4096,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64
              ] as CFDictionary) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: image, size: .zero)
        #else
        return UIImage(cgImage: image)
        #endif
    }
}
