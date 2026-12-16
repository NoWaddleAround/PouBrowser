"""Popup and redirect test page for Ruhe.

Run `python3 Scripts/popup-test/serve.py` from the project folder, then start the app in the simulator with
`xcrun simctl launch booted com.nowaddlearound.ruhe -lastURL http://localhost:8765/index.html`.
Expected: 1, 2, 3, 8 show a "blockiert" notice and the page stays; real clicks on 4 and 5 open new tabs; 7 loads; 6 opens Maps in the
browser, not the Maps app; 9 shows the notice and still reaches page 2; 10 shows "Kalender-Datei blockiert"; 11 shows "Popup blockiert" and the page stays; 12 shows "Popup blockiert" on the first tap and reads "12 erreicht" after the second; 13 and 14 load (a tapped link and a submitted form may leave the site);
the ad script line says "blockiert".
Open /clicks.html to compare primary click, a new tab, Cmd-click, and secondary click or a long press.
Open /gpc to check the Global Privacy Control signal for a document, its subframe, and a fetch.
Open /download-range.bin for a slow attachment with byte ranges. With ?replace=1 the server sends a changed
complete file when the browser requests a range. Each response records its HTTP status in the server log.
Open /download-range.bin?quit=1 in the macOS test build to keep a transfer active for the quit dialog.
"""
import http.server, os, time
from urllib.parse import parse_qs, urlsplit
os.chdir(os.path.dirname(os.path.abspath(__file__)))
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/hop':
            self.send_response(302); self.send_header('Location', 'http://127.0.0.1:8765/ad.html'); self.end_headers()
        elif self.path == '/check':   # like a bot check: with JavaScript off for localhost the app shows a hint
            self.send_response(403); self.send_header('Content-Type', 'text/html'); self.end_headers()
        elif self.path == '/spam':
            self.send_response(200); self.send_header('Content-Type', 'text/calendar'); self.end_headers()
            self.wfile.write(b'BEGIN:VCALENDAR\nEND:VCALENDAR\n')
        elif self.path == '/click-icon.svg':
            self.send_response(200)
            self.send_header('Content-Type', 'image/svg+xml')
            self.end_headers()
            self.wfile.write(b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 72 72"><circle cx="36" cy="36" r="31" fill="#17785e"/></svg>')
        elif self.path in ('/gpc', '/gpc/frame', '/gpc/resource'):
            signal = '1' if self.headers.get('Sec-GPC') == '1' else 'missing'
            self.send_response(200)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Type', 'text/plain' if self.path == '/gpc/resource' else 'text/html')
            self.end_headers()
            if self.path == '/gpc/resource':
                self.wfile.write(signal.encode())
            elif self.path == '/gpc/frame':
                self.wfile.write(f'<p>Frame Sec-GPC: {signal}</p>'.encode())
            else:
                self.wfile.write(f"""<!doctype html><meta charset="utf-8"><title>GPC test</title>
                    <p>Main Sec-GPC: {signal}</p>
                    <p id="navigator">Navigator GPC: pending</p>
                    <p id="resource">Fetch Sec-GPC: pending</p>
                    <iframe title="GPC frame" src="/gpc/frame"></iframe>
                    <script>
                    document.getElementById('navigator').textContent =
                        'Navigator GPC: ' + (navigator.globalPrivacyControl === true);
                    fetch('/gpc/resource').then(response => response.text()).then(value => {{
                        document.getElementById('resource').textContent = 'Fetch Sec-GPC: ' + value;
                    }});
                    </script>""".encode())
        elif self.path.partition('?')[0] == '/page2.html':
            time.sleep(1.5); super().do_GET()   # slow, so the hijack in test 9 lands mid-load
        elif self.path == '/performance-redirect':
            self.send_response(302)
            self.send_header('Location', '/performance.html?fixture-navigation')
            self.end_headers()
        elif self.path == '/performance-cache.txt':
            payload = b'Cacheable resource for the PouBrowser performance test.'
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Cache-Control', 'max-age=300')
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        elif self.path.partition('?')[0] == '/profile-cache-marker.txt':
            payload = str(time.monotonic_ns()).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Cache-Control', 'max-age=300')
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        elif self.path in ('/download-range.bin', '/download-range.bin?replace=1', '/download-range.bin?quit=1'):
            self.slow_download()
        else: super().do_GET()

    def do_POST(self):
        destination = urlsplit(self.path)
        if destination.path == '/mac-benchmark-sample':
            try:
                query = parse_qs(destination.query, max_num_fields=5)
            except ValueError:
                self.send_error(400)
                return
            if set(query) == {'event', 'run', 'tab', 'start', 'end'} and all(len(values) == 1 for values in query.values()):
                values = {key: items[0] for key, items in query.items()}
                event, run, tab = (values[key] for key in ('event', 'run', 'tab'))
                if event in ('page-ready', 'new-tab', 'tab-switch') and run.isalnum() and (tab.isdecimal() or tab == 'neu'):
                    try:
                        start, end = (float(values[key]) for key in ('start', 'end'))
                    except ValueError:
                        pass
                    else:
                        if 0 <= end - start <= 60_000 and len(run) <= 24 and len(tab) <= 3:
                            print(f'MacBenchmark {run} {tab} {event} {start:.3f} {end:.3f} {end-start:.3f}', flush=True)
                            self.send_response(204)
                            self.end_headers()
                            return
            self.send_error(400)
            return
        if self.path != '/popup-flow-post':
            self.send_error(404)
            return
        proof = b'proof=original-request'
        if self.headers.get('Content-Length') != str(len(proof)):
            self.send_error(400)
            return
        self.connection.settimeout(3)
        try:
            received = self.rfile.read(len(proof))
        except TimeoutError:
            self.send_error(408)
            return
        if received != proof:
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.end_headers()
        self.wfile.write(b'Original POST body received')

    def slow_download(self):
        length = 8 * 1024 * 1024
        tag = '"poubrowser-range-v1"'
        start = 0
        version = b'A'
        requested = self.headers.get('Range', '')
        if requested and self.path.endswith('?replace=1'):
            tag = '"poubrowser-range-v2"'
            version = b'B'
        elif self.headers.get('If-Range') == tag and requested.startswith('bytes=') and requested.endswith('-'):
            offset = requested[6:-1]
            if offset.isascii() and offset.isdigit() and len(offset) <= 8:
                start = int(offset)
                if start >= length:
                    self.send_error(416)
                    return
        self.send_response(206 if start else 200)
        if start:
            self.send_header('Content-Range', f'bytes {start}-{length - 1}/{length}')
        self.send_header('Content-Length', str(length - start))
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Disposition', 'attachment; filename="download-range.bin"')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('ETag', tag)
        self.end_headers()
        chunk = version * (64 * 1024)
        delay = 0.8 if self.path.endswith('?quit=1') else 0.08
        try:
            while start < length:
                self.wfile.write(chunk[:length - start])
                start += len(chunk)
                time.sleep(delay)
        except (BrokenPipeError, ConnectionResetError):
            pass

http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
