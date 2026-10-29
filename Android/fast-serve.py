"""fast-install.sh 用的小文件服务器，能分段下载（HTTP Range）：python3 fast-serve.py 目录 地址 端口。
红米经 Tailscale 到电脑每条连接只有 ~90 KB/s，16 段同时下能到 ~640 KB/s（10-29 实测，跟红米走公网单条差不多）。"""
import http.server, os, re, sys
root, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        p = os.path.join(root, os.path.basename(self.path.split('?')[0]))
        if not os.path.isfile(p):
            self.send_error(404); return
        size = os.path.getsize(p); a, b = 0, size - 1
        m = re.match(r'bytes=(\d+)-(\d*)', self.headers.get('Range', ''))
        if m:
            a = int(m.group(1)); b = min(int(m.group(2)) if m.group(2) else b, size - 1)
            self.send_response(206); self.send_header('Content-Range', f'bytes {a}-{b}/{size}')
        else:
            self.send_response(200)
        self.send_header('Content-Length', str(b - a + 1)); self.end_headers()
        with open(p, 'rb') as f:
            f.seek(a); left = b - a + 1
            while left > 0:
                d = f.read(min(65536, left))
                if not d: break
                self.wfile.write(d); left -= len(d)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer((host, port), H).serve_forever()
