# -*- coding: utf-8 -*-
"""ENPPC bibliotheque - serveur de bibliotheque partagee (reseau local).
Sur cette machine (localhost) : mode gestion (ajouter, convertir, editer, supprimer).
Depuis les autres appareils du reseau : mode LECTURE SEULE (pas de telechargement).
Les livres sont stockes dans le dossier 'bibliotheque' a cote de ce script.
"""
import os, sys, json, uuid, base64, mimetypes, threading, urllib.parse, socket, datetime
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

ROOT = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(ROOT, 'bibliotheque')
FILES = os.path.join(DATA, 'files')
COVERS = os.path.join(DATA, 'covers')
LIBFILE = os.path.join(DATA, 'library.json')
PORT = int(os.environ.get('ENPPC_PORT', '8080'))
LOCK = threading.Lock()

for d in (DATA, FILES, COVERS):
    os.makedirs(d, exist_ok=True)

def load_lib():
    try:
        with open(LIBFILE, 'r', encoding='utf-8') as f:
            v = json.load(f)
        return v if isinstance(v, list) else []
    except Exception:
        return []

def save_lib(lib):
    tmp = LIBFILE + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(lib, f, ensure_ascii=False, indent=1)
    os.replace(tmp, LIBFILE)

def public_book(b):
    out = dict(b)
    out['cover'] = ('/api/cover/' + b['id'] + '?v=' + str(b.get('coverVersion', 0))) if b.get('coverFile') else ''
    out.pop('coverFile', None)
    return out

def now_iso():
    return datetime.datetime.now().isoformat()

MIMES = {'.epub': 'application/epub+zip', '.pdf': 'application/pdf', '.txt': 'text/plain; charset=utf-8',
         '.html': 'text/html; charset=utf-8', '.htm': 'text/html; charset=utf-8',
         '.docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
         '.mobi': 'application/x-mobipocket-ebook', '.azw3': 'application/vnd.amazon.ebook',
         '.fb2': 'application/x-fictionbook+xml', '.djvu': 'image/vnd.djvu'}

class H(BaseHTTPRequestHandler):
    server_version = 'ENPPC-Bibliotheque/1.0'

    def log_message(self, fmt, *args):
        sys.stdout.write('%s - %s\n' % (self.address_string(), fmt % args))
        sys.stdout.flush()

    def is_admin(self):
        return self.client_address[0] in ('127.0.0.1', '::1', '::ffff:127.0.0.1')

    def send_json(self, obj, status=200):
        data = json.dumps(obj, ensure_ascii=False).encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)

    def send_err(self, status, msg):
        self.send_json({'error': msg}, status)

    def stream_file(self, fp, cache='no-cache', mime=None):
        try:
            size = os.path.getsize(fp)
        except OSError:
            return self.send_err(404, 'not found')
        if not mime:
            ext = os.path.splitext(fp)[1].lower()
            mime = mimetypes.guess_type(fp)[0] or 'application/octet-stream'
            if ext == '.js': mime = 'application/javascript; charset=utf-8'
            elif ext == '.html': mime = 'text/html; charset=utf-8'
            elif ext == '.css': mime = 'text/css; charset=utf-8'
            elif ext == '.svg': mime = 'image/svg+xml'
        start, end, status = 0, size - 1, 200
        rng = self.headers.get('Range')
        if rng and rng.startswith('bytes='):
            try:
                parts = rng[6:].split('-')
                if parts[0] == '':
                    start = max(0, size - int(parts[1])); end = size - 1
                else:
                    start = int(parts[0]); end = int(parts[1]) if len(parts) > 1 and parts[1] else size - 1
                if start > end or start >= size: raise ValueError()
                end = min(end, size - 1); status = 206
            except Exception:
                start, end, status = 0, size - 1, 200
        length = end - start + 1
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(length))
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Cache-Control', cache)
        self.send_header('X-Content-Type-Options', 'nosniff')
        if status == 206:
            self.send_header('Content-Range', 'bytes %d-%d/%d' % (start, end, size))
        self.end_headers()
        if self.command == 'HEAD': return
        try:
            with open(fp, 'rb') as f:
                f.seek(start); remaining = length
                while remaining > 0:
                    chunk = f.read(min(65536, remaining))
                    if not chunk: break
                    self.wfile.write(chunk); remaining -= len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(parsed.path)
        if path == '/api/config':
            return self.send_json({'mode': 'admin' if self.is_admin() else 'reader', 'name': 'ENPPC bibliotheque'})
        if path == '/api/books':
            with LOCK:
                lib = load_lib()
            return self.send_json([public_book(b) for b in lib])
        if path.startswith('/api/cover/'):
            bid = path.split('/')[-1]
            with LOCK:
                lib = load_lib()
            b = next((x for x in lib if x['id'] == bid), None)
            if not b or not b.get('coverFile'): return self.send_err(404, 'no cover')
            fp = os.path.join(COVERS, os.path.basename(b['coverFile']))
            if not os.path.isfile(fp): return self.send_err(404, 'no cover')
            return self.stream_file(fp, cache='private, max-age=300')
        if path.startswith('/api/file/'):
            bid = path.split('/')[-1]
            with LOCK:
                lib = load_lib()
            b = next((x for x in lib if x['id'] == bid), None)
            if not b: return self.send_err(404, 'not found')
            fp = os.path.join(FILES, os.path.basename(b['fileStored']))
            if not os.path.isfile(fp): return self.send_err(404, 'missing')
            return self.stream_file(fp, cache='no-store', mime=MIMES.get(os.path.splitext(fp)[1].lower()))
        rel = path.lstrip('/')
        if rel == '': rel = 'index.html'
        if rel == 'index.html' or rel.startswith('libs/'):
            fp = os.path.normpath(os.path.join(ROOT, rel))
            if fp.startswith(os.path.normpath(ROOT) + os.sep) and os.path.isfile(fp):
                return self.stream_file(fp, cache='no-cache')
        return self.send_err(404, 'not found')

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path != '/api/books': return self.send_err(404, 'not found')
        if not self.is_admin(): return self.send_err(403, 'lecture seule')
        qs = urllib.parse.parse_qs(parsed.query)
        try: meta = json.loads(qs.get('meta', ['{}'])[0])
        except Exception: meta = {}
        name = qs.get('name', ['livre.bin'])[0]
        try: length = int(self.headers.get('Content-Length', '0'))
        except ValueError: length = 0
        if length <= 0: return self.send_err(400, 'fichier vide')
        ext = os.path.splitext(name)[1].lower().lstrip('.') or 'bin'
        if len(ext) > 8 or not ext.isalnum(): ext = 'bin'
        bid = uuid.uuid4().hex[:12]
        stored = bid + '.' + ext
        fp = os.path.join(FILES, stored)
        remaining = length
        with open(fp, 'wb') as f:
            while remaining > 0:
                chunk = self.rfile.read(min(65536, remaining))
                if not chunk: break
                f.write(chunk); remaining -= len(chunk)
        book = {
            'id': bid, 'title': meta.get('title') or os.path.splitext(name)[0] or 'Sans titre',
            'authors': meta.get('authors') or [], 'format': (meta.get('format') or ext).upper(),
            'fileName': name, 'fileStored': stored, 'size': length,
            'addedDate': meta.get('addedDate') or now_iso(), 'pubdate': meta.get('pubdate') or '',
            'rating': meta.get('rating') or 0, 'tags': meta.get('tags') or [], 'series': meta.get('series') or '',
            'publisher': meta.get('publisher') or '', 'languages': meta.get('languages') or [],
            'identifiers': meta.get('identifiers') or {}, 'comments': meta.get('comments') or '',
            'coverFile': '', 'coverVersion': 0
        }
        with LOCK:
            lib = load_lib(); lib.append(book); save_lib(lib)
        sys.stdout.write('Livre ajoute : %s (%s, %d octets)\n' % (book['title'], book['format'], length)); sys.stdout.flush()
        return self.send_json(public_book(book), 201)

    def do_PUT(self):
        parsed = urllib.parse.urlparse(self.path)
        if not self.is_admin(): return self.send_err(403, 'lecture seule')
        parts = [p for p in parsed.path.split('/') if p]
        try: length = int(self.headers.get('Content-Length', '0'))
        except ValueError: length = 0
        body = self.rfile.read(length) if length > 0 else b''
        if len(parts) == 3 and parts[0] == 'api' and parts[1] == 'books':
            bid = parts[2]
            try: data = json.loads(body.decode('utf-8') or '{}')
            except Exception: return self.send_err(400, 'json invalide')
            allowed = ['title', 'authors', 'series', 'publisher', 'pubdate', 'languages', 'tags', 'rating', 'identifiers', 'comments', 'fileName']
            with LOCK:
                lib = load_lib(); b = next((x for x in lib if x['id'] == bid), None)
                if not b: return self.send_err(404, 'livre introuvable')
                for k in allowed:
                    if k in data: b[k] = data[k]
                save_lib(lib)
            return self.send_json(public_book(b))
        if len(parts) == 4 and parts[0] == 'api' and parts[1] == 'books' and parts[3] == 'cover':
            bid = parts[2]
            try: data = json.loads(body.decode('utf-8') or '{}')
            except Exception: return self.send_err(400, 'json invalide')
            du = data.get('dataUrl') or ''
            if not du.startswith('data:') or ';base64,' not in du: return self.send_err(400, 'image invalide')
            head, b64 = du.split(';base64,', 1)
            mime = head[5:].split(';')[0] if head.startswith('data:') else 'image/png'
            ext = {'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif', 'image/svg+xml': 'svg'}.get(mime, 'png')
            try: raw = base64.b64decode(b64)
            except Exception: return self.send_err(400, 'image invalide')
            if len(raw) > 8 * 1024 * 1024: return self.send_err(413, 'image trop grande')
            fn = bid + '.' + ext
            with open(os.path.join(COVERS, fn), 'wb') as f: f.write(raw)
            old = ''
            with LOCK:
                lib = load_lib(); b = next((x for x in lib if x['id'] == bid), None)
                if not b: return self.send_err(404, 'livre introuvable')
                old = b.get('coverFile') or ''
                b['coverFile'] = fn; b['coverVersion'] = int(b.get('coverVersion') or 0) + 1
                save_lib(lib)
            if old and old != fn:
                try: os.remove(os.path.join(COVERS, os.path.basename(old)))
                except OSError: pass
            return self.send_json(public_book(b))
        return self.send_err(404, 'not found')

    def do_DELETE(self):
        parsed = urllib.parse.urlparse(self.path)
        if not self.is_admin(): return self.send_err(403, 'lecture seule')
        parts = [p for p in parsed.path.split('/') if p]
        if not (len(parts) == 3 and parts[0] == 'api' and parts[1] == 'books'): return self.send_err(404, 'not found')
        bid = parts[2]
        with LOCK:
            lib = load_lib(); b = next((x for x in lib if x['id'] == bid), None)
            if not b: return self.send_err(404, 'livre introuvable')
            lib = [x for x in lib if x['id'] != bid]; save_lib(lib)
        for fn, folder in ((b.get('fileStored'), FILES), (b.get('coverFile'), COVERS)):
            if fn:
                try: os.remove(os.path.join(folder, os.path.basename(fn)))
                except OSError: pass
        sys.stdout.write('Livre supprime : %s\n' % (b.get('title') or bid)); sys.stdout.flush()
        return self.send_json({'deleted': bid})

def lan_ips():
    ips = set()
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(('8.8.8.8', 80)); ips.add(s.getsockname()[0]); s.close()
    except Exception:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if not ip.startswith('127.'): ips.add(ip)
    except Exception:
        pass
    return sorted(ips)

def main():
    global PORT
    if len(sys.argv) > 1:
        try: PORT = int(sys.argv[1])
        except ValueError: pass
    try:
        httpd = ThreadingHTTPServer(('0.0.0.0', PORT), H)
    except OSError as e:
        print('Impossible de demarrer sur le port %d : %s' % (PORT, e))
        print('Un autre programme utilise peut-etre deja ce port. Fermez-le ou changez le port dans le .bat.')
        try: input('Appuyez sur Entree pour fermer...')
        except Exception: pass
        return
    print('=' * 64)
    print(' ENPPC bibliotheque - serveur de bibliotheque partagee')
    print('=' * 64)
    print(' GESTION (sur cette machine) :  http://localhost:%d/' % PORT)
    for ip in lan_ips():
        print(' LECTEURS (lecture seule)   :  http://%s:%d/' % (ip, PORT))
    print('')
    print(' Livres stockes sur ce disque : %s' % DATA)
    print(' Gardez cette fenetre ouverte. Fermez-la (ou Ctrl+C) pour arreter.')
    print('')
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print('Serveur arrete.')

if __name__ == '__main__':
    main()
