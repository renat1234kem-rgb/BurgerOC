#!/usr/bin/env python3
"""BurgerTube: медиасервер. Нужны: Python 3.9+, ffmpeg в PATH, pip install yt-dlp pillow
Запуск: python tube_server.py            (только этот компьютер, порт 8000)"""
import argparse, base64, glob, hashlib, io, os, shutil, subprocess, tempfile, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs, unquote_to_bytes

CACHE = os.path.join(tempfile.gettempdir(), "burgertube")
MAX_SECONDS = 3 * 3600
FRAME_MP3, BYTES_MP3 = 0.024, 288          # MP3 CBR 96k 48kHz моно
jobs, lock = {}, threading.Lock()
RU = dict(zip("абвгдеёжзийклмнопрстуфхцчшщъыьэюя",
    "a b v g d e e zh z i y k l m n o p r s t u f h ts ch sh sch - y - e yu ya".split()))

def ascii_name(s):
    """Экран CC не умеет UTF-8: транслитерируем."""
    out = ""
    for ch in str(s):
        r = RU.get(ch.lower())
        if r is not None:
            r = "" if r == "-" else r
            out += r.capitalize() if ch.isupper() else r
        elif 32 <= ord(ch) < 127:
            out += ch
    return out.strip()[:80] or "video"

def ydl(opts):
    import yt_dlp
    return yt_dlp.YoutubeDL({"quiet": True, "noplaylist": True, "no_warnings": True, **opts})

def search(q):
    with ydl({"extract_flat": True}) as y:
        info = y.extract_info("ytsearch8:" + q, download=False)
    return "".join(f"{e['id']}\t{ascii_name(e.get('title'))}\t{int(e.get('duration') or 0)}\n"
                   for e in info.get("entries", []))

def run_job(j, q, w, h, aw, ah, fps):
    try:
        url = q if q.startswith(("http://", "https://")) else "https://www.youtube.com/watch?v=" + q
        fmt = "ba/b" if not w else "bv*[height<=480]+ba/b[height<=480]/b"
        j["msg"] = "Downloading..."
        with ydl({"format": fmt, "outtmpl": os.path.join(j["dir"], "src.%(ext)s"),
                  "merge_output_format": "mkv"}) as y:
            info = y.extract_info(url, download=False)
            if (info.get("duration") or 0) > MAX_SECONDS or info.get("is_live"):
                raise RuntimeError("Too long or live stream")
            j["title"] = ascii_name(info.get("title"))
            y.process_ie_result(info, download=True)
        src = [f for f in glob.glob(os.path.join(j["dir"], "src.*")) if not f.endswith(".part")][0]
        ff = ["ffmpeg", "-y", "-loglevel", "error", "-i", src]
        j["msg"] = "Audio..."
        mp3 = os.path.join(j["dir"], "a.mp3")
        subprocess.run(ff + ["-vn", "-ac", "1", "-ar", "48000", "-c:a", "libmp3lame", "-b:a", "96k",
                             "-reservoir", "0", "-write_xing", "0", "-id3v2_version", "0",
                             "-map_metadata", "-1", mp3], check=True)
        j["dur"] = os.path.getsize(mp3) / BYTES_MP3 * FRAME_MP3
        if not w:
            j["state"] = "ready"
            return
        j["msg"] = "Video..."
        # aw:ah - физические пропорции экрана, w x h - его пиксели (у DirectGPU они не квадратные)
        ch = max(2, round(w * ah / aw))
        vf = (f"fps={fps},scale={w}:{ch}:force_original_aspect_ratio=decrease,"
              f"pad={w}:{ch}:(ow-iw)/2:(oh-ih)/2,scale={w}:{h},setsar=1")
        p = subprocess.Popen(ff + ["-an", "-vf", vf, "-q:v", "7", os.path.join(j["dir"], "%06d.jpg")])
        j["proc"] = p
        while p.poll() is None:
            if os.path.exists(os.path.join(j["dir"], "%06d.jpg" % (fps * 3))):
                j["state"] = "ready"       # можно начинать, остальное досчитается
            try:
                p.wait(0.3)
            except subprocess.TimeoutExpired:
                pass
        if p.returncode:
            raise RuntimeError("ffmpeg failed (video)")
        j["done"] = True
        j["state"] = "ready"
    except Exception as e:
        j["state"], j["msg"] = "error", ascii_name(str(e))

def load(q, w, h, aw, ah, fps):
    key = hashlib.sha1(repr((q, w, h, aw, ah, fps)).encode()).hexdigest()[:12]
    with lock:
        if key not in jobs or jobs[key]["state"] == "error":
            for old in list(jobs):         # храним только последние два ролика
                if len(jobs) < 2:
                    break
                o = jobs.pop(old)
                if o.get("proc"):
                    o["proc"].kill()
                shutil.rmtree(o["dir"], ignore_errors=True)
            d = os.path.join(CACHE, key)
            shutil.rmtree(d, ignore_errors=True)
            os.makedirs(d)
            jobs[key] = {"dir": d, "state": "work", "msg": "Starting...", "title": "", "dur": 0, "done": False}
            threading.Thread(target=run_job, args=(jobs[key], q, w, h, aw, ah, fps), daemon=True).start()
    return key

def jpeg_line(data):
    # DirectGPU кэширует кадры по хэшу первой тысячи байт (заголовок + чёрные поля),
    # и показывает старый кадр. Случайный JPEG-комментарий в начале делает хэш уникальным.
    com = b"\xff\xfe\x00\x42" + os.urandom(64)
    return base64.b64encode(data[:2] + com + data[2:])

def blit_frame(path):
    """Кадр для обычного монитора: палитра из 16 цветов + 3 строки на строку символов.
    Символ шлём как 64+маска (печатный ASCII), Lua превратит в 128+маска."""
    from PIL import Image
    im = Image.open(path).convert("RGB").quantize(16)
    pal = (im.getpalette() + [0] * 48)[:48]
    cols = [pal[i:i + 3] for i in range(0, 48, 3)]
    dist = [[sum((a - b) ** 2 for a, b in zip(c, d)) for d in cols] for c in cols]
    px, (W, H), memo = im.tobytes(), im.size, {}
    out = ["".join("%02x%02x%02x" % tuple(c) for c in cols)]
    for y in range(0, H - 2, 3):
        chars, fg, bg = [], [], []
        rows = [px[(y + i) * W:(y + i + 1) * W] for i in range(3)]
        for x in range(0, W - 1, 2):
            cell = rows[0][x:x + 2] + rows[1][x:x + 2] + rows[2][x:x + 2]
            r = memo.get(cell)
            if r is None:
                back = cell[5]
                others = [c for c in cell if c != back]
                front = max(others, key=others.count) if others else back
                bits = 0
                for i in range(5):
                    if dist[cell[i]][front] < dist[cell[i]][back]:
                        bits |= 1 << i
                r = memo[cell] = (chr(64 + bits), "%x" % front, "%x" % back)
            chars.append(r[0]); fg.append(r[1]); bg.append(r[2])
        out += ["".join(chars), "".join(fg), "".join(bg)]
    return "\n".join(out).encode()

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, data, code=200):
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        u = urlsplit(self.path)
        a = {k: v[0] for k, v in parse_qs(u.query, encoding="latin-1").items()}
        if "q" in a:                       # русский запрос: UTF-8 (мод Unicode) или cp1251 (режим Driver)
            raw = a["q"].encode("latin-1")
            try:
                a["q"] = raw.decode("utf-8")
            except UnicodeDecodeError:
                a["q"] = raw.decode("cp1251", "replace")
        try:
            if u.path == "/search":
                return self.send(search(a["q"]).encode())
            if u.path == "/load":
                num = lambda k, hi: max(0, min(hi, int(float(a.get(k, 0)))))
                w, h = num("w", 2624), num("h", 1296)
                return self.send(load(a["q"].strip(), w, h, num("aw", 4000) or w or 1,
                                      num("ah", 4000) or h or 1, num("fps", 20) or 8).encode())
            j = jobs[a["job"]]
            if u.path == "/status":
                return self.send(f"{j['state']}\t{j['msg']}\t{j['title']}\t{j['dur']:.1f}".encode())
            if u.path == "/audio":
                with open(os.path.join(j["dir"], "a.mp3"), "rb") as f:
                    f.seek(int(float(a.get("t", 0)) / FRAME_MP3) * BYTES_MP3)
                    return self.send(f.read(int(min(300, float(a.get("len", 300))) / FRAME_MP3) * BYTES_MP3))
            if u.path == "/video":
                first, n = int(a["f"]), min(40, int(a["n"]))
                files = []
                for i in range(first, first + n):          # кадр i лежит в файле i+1
                    p = os.path.join(j["dir"], "%06d.jpg" % (i + 1))
                    nxt = os.path.join(j["dir"], "%06d.jpg" % (i + 2))
                    if not os.path.exists(p) or not (j["done"] or os.path.exists(nxt)):
                        break
                    files.append(p)
                if a.get("kind") == "blit":
                    return self.send(b"\n".join(map(blit_frame, files)))
                return self.send(b"\n".join(jpeg_line(open(p, "rb").read()) for p in files))
            self.send(b"not found", 404)
        except Exception as e:
            self.send(ascii_name(str(e)).encode(), 500)

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8000)
    args = ap.parse_args()
    if not shutil.which("ffmpeg"):
        raise SystemExit("ffmpeg not found in PATH")
    shutil.rmtree(CACHE, ignore_errors=True)
    print(f"BurgerTube server: http://{args.host}:{args.port}")
    ThreadingHTTPServer((args.host, args.port), Handler).serve_forever()
