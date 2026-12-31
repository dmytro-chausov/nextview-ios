import http.server as h,os
class S(h.SimpleHTTPRequestHandler):
    def log_message(s,*a): pass
    def do_GET(s):
        p=s.path.split('?')[0]; ua=s.headers.get('User-Agent','')[:22]
        print('SRV',s.path,'| cookies:',s.headers.get('Cookie'),'|',ua,flush=True)
        if p=='/page':
            b=b'<html>hi</html>'; s.send_response(200); s.send_header('Set-Cookie','sess=page; path=/; HttpOnly; SameSite=Lax'); s.send_header('Set-Cookie','kept=page; path=/; HttpOnly; Max-Age=99999; SameSite=Lax')
            s.send_header('Content-Type','text/html'); s.send_header('Content-Length',str(len(b))); s.end_headers(); s.wfile.write(b); return
        if p=='/check': b=b'ok'; s.send_response(200); s.send_header('Content-Length','2'); s.end_headers(); s.wfile.write(b); return
        f='lab/media/cutts/'+os.path.basename(p)
        if not os.path.isfile(f): s.send_response(404); s.send_header('Content-Length','0'); s.end_headers(); return
        b=open(f,'rb').read(); s.send_response(200); s.send_header('Set-Cookie','sess=PLAYER; path=/; HttpOnly; SameSite=Lax'); s.send_header('Set-Cookie','kept=PLAYER; path=/; HttpOnly; Max-Age=99999; SameSite=Lax')
        s.send_header('Content-Type','application/vnd.apple.mpegurl' if f.endswith('m3u8') else 'text/vtt' if f.endswith('vtt') else 'video/mp2t'); s.send_header('Content-Length',str(len(b))); s.end_headers(); s.wfile.write(b)
h.ThreadingHTTPServer(('127.0.0.1',8099),S).serve_forever()
